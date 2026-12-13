// Niyam release pipeline.
// Every sh step uses single quotes so the shell, not Groovy, expands secrets.
// Every sh step starts with a shebang because the Jenkins controller's global
// shell setting may point to a path that does not exist on the build agent.
pipeline {
  agent { label 'niyam' } // Any node with Docker, Ansible and cluster access (WSL or macOS).

  triggers {
    githubPush()
    pollSCM('H/2 * * * *') // Fallback when the webhook relay is unavailable.
  }

  options {
    disableConcurrentBuilds()
    timeout(time: 60, unit: 'MINUTES')
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  environment {
    // Required, with no default: each machine builds for its own CPU architecture,
    // so two machines must never share image tags. Every Jenkins sets
    // NIYAM_DOCKERHUB_NS in its own global properties.
    DOCKERHUB_NS = "${env.NIYAM_DOCKERHUB_NS ?: ''}"
    INVENTORY = 'ansible/inventory/hosts.ini'
    // Resolved with curl --resolve, so no hosts-file entry is needed (B40).
    LOGSTASH_HOST = 'logstash.niyam.local'
    NOTIFY_EMAIL = 'garvgrez@gmail.com'
    ANSIBLE_CONFIG = "${WORKSPACE}/ansible/ansible.cfg"
    // Do not declare DEPLOYED here: environment values cannot be reassigned from script{}.
  }

  stages {
    stage('Init') {
      steps {
        script {
          if (!env.DOCKERHUB_NS) {
            error 'Set NIYAM_DOCKERHUB_NS in Jenkins global properties ' +
              '(Manage Jenkins -> System -> Environment variables). It has no default ' +
              'because images are architecture-specific and must not share tags.'
          }
          env.IMAGE_TAG = sh(
            returnStdout: true,
            script: '#!/bin/bash\ngit rev-parse --short=7 HEAD'
          ).trim()
          currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.IMAGE_TAG}"
        }
      }
    }

    stage('Unit tests') {
      steps {
        sh '''#!/bin/bash
          set -euo pipefail
          docker build -f services/api/Dockerfile --target test -t "niyam-api-test:$IMAGE_TAG" .
        '''
      }
    }

    stage('Build images') {
      steps {
        sh '''#!/bin/bash
          set -euo pipefail
          docker build -f services/api/Dockerfile --target runtime \
            --build-arg "APP_VERSION=$IMAGE_TAG" -t "$DOCKERHUB_NS/niyam-api:$IMAGE_TAG" .
          docker build --build-arg "APP_VERSION=$IMAGE_TAG" \
            -t "$DOCKERHUB_NS/niyam-web:$IMAGE_TAG" services/web
        '''
      }
    }

    // Stops a quality regression before anything reaches Docker Hub (PRD IR-1).
    stage('Eval gate') {
      steps {
        sh '''#!/bin/bash
          set -euo pipefail
          bash scripts/ci_eval.sh
        '''
      }
    }

    stage('Scan') {
      steps {
        sh '''#!/bin/bash
          set -euo pipefail
          # Unfixed base-image CVEs cannot be acted on, so they must not block a
          # release (WHAT_WILL_BREAK B25).
          for image in "$DOCKERHUB_NS/niyam-api:$IMAGE_TAG" "$DOCKERHUB_NS/niyam-web:$IMAGE_TAG"; do
            trivy image --quiet --exit-code 1 --severity CRITICAL --ignore-unfixed "$image"
          done
        '''
      }
    }

    stage('Push to Docker Hub') {
      steps {
        withCredentials([usernamePassword(
          credentialsId: 'dockerhub',
          usernameVariable: 'DH_USER',
          passwordVariable: 'DH_PASS'
        )]) {
          sh '''#!/bin/bash
            set -euo pipefail
            DOCKER_CONFIG="$(mktemp -d)"
            export DOCKER_CONFIG
            trap 'rm -rf "$DOCKER_CONFIG"' EXIT
            printf '%s' "$DH_PASS" | docker login -u "$DH_USER" --password-stdin
            docker push "$DOCKERHUB_NS/niyam-api:$IMAGE_TAG"
            docker push "$DOCKERHUB_NS/niyam-web:$IMAGE_TAG"
          '''
        }
      }
    }

    stage('Deploy (Ansible)') {
      steps {
        // Only settable from script{}: environment{} values cannot be reassigned (B29).
        script { env.DEPLOYED = 'true' }
        withCredentials([string(credentialsId: 'ansible-vault-pass', variable: 'ANSIBLE_VAULT_PASS')]) {
          sh '''#!/bin/bash
            set -euo pipefail
            ansible-playbook -i "$INVENTORY" ansible/playbooks/deploy.yml \
              -e "image_tag=$IMAGE_TAG" -e "dockerhub_ns=$DOCKERHUB_NS" \
              --vault-password-file ansible/scripts/vault-pass.sh
          '''
        }
      }
    }

    stage('Verify') {
      steps {
        sh '''#!/bin/bash
          set -euo pipefail
          bash scripts/smoke.sh "$IMAGE_TAG"
        '''
        sh '''#!/bin/bash
          set -euo pipefail
          mkdir -p eval/results
          # The readable table goes to stderr; stdout is one eval.result event.
          bash scripts/live_eval.sh | tee "eval/results/live-$IMAGE_TAG.json"
        '''
        sh '''#!/bin/bash
          set -euo pipefail
          # Filebeat only tails pod logs, and this ran on the host, so the event is
          # posted straight into the Logstash HTTP input (PRD IR-3).
          curl --silent --show-error --fail --max-time 15 \
            --resolve "$LOGSTASH_HOST:80:127.0.0.1" \
            --header 'content-type: application/json' \
            --data-binary "@eval/results/live-$IMAGE_TAG.json" \
            "http://$LOGSTASH_HOST/" >/dev/null
        '''
        withCredentials([string(credentialsId: 'ansible-vault-pass', variable: 'ANSIBLE_VAULT_PASS')]) {
          sh '''#!/bin/bash
            set -euo pipefail
            ansible-playbook -i "$INVENTORY" ansible/playbooks/mark_good.yml \
              -e "image_tag=$IMAGE_TAG" \
              --vault-password-file ansible/scripts/vault-pass.sh
          '''
        }
      }
    }
  }

  post {
    failure {
      script {
        if (env.DEPLOYED == 'true') {
          withCredentials([string(credentialsId: 'ansible-vault-pass', variable: 'ANSIBLE_VAULT_PASS')]) {
            sh '''#!/bin/bash
              set -euo pipefail
              ansible-playbook -i "$INVENTORY" ansible/playbooks/rollback.yml \
                --vault-password-file ansible/scripts/vault-pass.sh
            '''
          }
        } else {
          echo 'Nothing was deployed, so there is nothing to roll back.'
        }
      }
      mail to: env.NOTIFY_EMAIL,
        subject: "FAILED ${env.JOB_NAME} #${env.BUILD_NUMBER} (${env.IMAGE_TAG})",
        body: """Build ${env.BUILD_NUMBER} of ${env.JOB_NAME} failed.

Commit:   ${env.IMAGE_TAG}
Rollback: ${env.DEPLOYED == 'true' ? 'ran, back on the last good tag' : 'not needed, nothing was deployed'}

Console:  ${env.BUILD_URL}console
"""
    }
    fixed {
      mail to: env.NOTIFY_EMAIL,
        subject: "Back to normal: ${env.JOB_NAME} #${env.BUILD_NUMBER} (${env.IMAGE_TAG})",
        body: """${env.JOB_NAME} is green again on commit ${env.IMAGE_TAG}.

Console: ${env.BUILD_URL}console
"""
    }
    always {
      archiveArtifacts artifacts: 'eval/results/*.json', allowEmptyArchive: true
    }
    cleanup {
      sh '''#!/bin/bash
        docker image rm "niyam-api-test:${IMAGE_TAG:-none}" \
          "$DOCKERHUB_NS/niyam-api:${IMAGE_TAG:-none}" \
          "$DOCKERHUB_NS/niyam-web:${IMAGE_TAG:-none}" >/dev/null 2>&1 || true
      '''
    }
  }
}
